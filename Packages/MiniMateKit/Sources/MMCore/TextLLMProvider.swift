import Foundation

/// 供 `TextLLMProvider` 指定严格 JSON Schema 响应格式的轻量描述。
public struct TextLLMJSONSchema: Sendable, Equatable {
    public let name: String
    public let strict: Bool
    public let schemaJSONData: Data

    public init(name: String, strict: Bool = true, schemaJSONData: Data) {
        self.name = name
        self.strict = strict
        self.schemaJSONData = schemaJSONData
    }
}

public protocol TextLLMProvider: Sendable {
    func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data
    func completeJSON(
        system: String,
        user: String,
        responseSchema: TextLLMJSONSchema?,
        timeout: Duration
    ) async throws -> Data
}

public extension TextLLMProvider {
    func completeJSON(
        system: String,
        user: String,
        responseSchema: TextLLMJSONSchema?,
        timeout: Duration
    ) async throws -> Data {
        try await completeJSON(system: system, user: user, timeout: timeout)
    }
}

public enum TextLLMError: Error, Sendable, Equatable {
    case unavailable, timedOut, invalidResponse
}

/// Explicit opt-in. Legacy providers may silently discard responseSchema.
package protocol TreasureFinalProvider: TextLLMProvider {}
