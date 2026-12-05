import Foundation
import MMCore

public struct MockTextLLMProvider: TextLLMProvider {
    public init() {}
    public func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data {
        try Task.checkCancellation()
        guard let marker = user.range(of: "【对话记录】") else { throw TextLLMError.invalidResponse }
        let text = user[marker.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw TextLLMError.invalidResponse }
        struct Output: Encodable { let summary: String; let facts: [String]; let obsolete: [String] }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(Output(summary: "[MOCK] " + text.prefix(180), facts: [], obsolete: []))
    }
}
