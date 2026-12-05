import Foundation
import MMCore
import Testing
@testable import MMConversation

struct MockTextLLMProviderTests {
    @Test func deterministicJSONAndMissingConversation() async throws {
        let mock = MockTextLLMProvider(), request = "【已知事实】\nsecret outside conversation\n\n【对话记录】\n" + String(repeating: "测", count: 220)
        let a = try await mock.completeJSON(system:"",user:request,timeout:.seconds(30))
        let b = try await mock.completeJSON(system:"",user:request,timeout:.seconds(30))
        #expect(a == b)
        let json = try #require(JSONSerialization.jsonObject(with:a) as? [String:Any])
        #expect(json["summary"] as? String == "[MOCK] " + String(repeating:"测",count:180))
        #expect((json["facts"] as? [Any])?.isEmpty == true)
        #expect((json["obsolete"] as? [Any])?.isEmpty == true)
        await #expect(throws: TextLLMError.invalidResponse) { try await mock.completeJSON(system:"",user:"missing",timeout:.seconds(30)) }
    }
    @Test func cooperatesWithCancellation() async {
        let task = Task {
            try Task.checkCancellation()
            return try await MockTextLLMProvider().completeJSON(system:"",user:"【对话记录】\nx",timeout:.seconds(30))
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
