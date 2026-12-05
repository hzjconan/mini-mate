import Foundation

public protocol TextLLMProvider: Sendable {
    func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data
}
public enum TextLLMError: Error, Sendable, Equatable {
    case unavailable, timedOut, invalidResponse
}
