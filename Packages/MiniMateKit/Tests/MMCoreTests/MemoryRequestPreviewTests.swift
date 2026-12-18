#if DEBUG
import Foundation
import MMCore
import Testing

struct MemoryRequestPreviewTests {
    private struct Stub: TextLLMProvider {
        let hook: @Sendable () -> Void
        func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data {
            hook()
            return Data("原始回应".utf8)
        }
    }

    @Test func phase5fPreviewForeground() throws {
        let preview = MemoryRequestPreview()
        #expect(preview.enabled)
        let session = UUID()
        for name in ["第一条", "第二条"] {
            let batch = preview.begin(session: session, kind: "final", redact: { $0 })
            let handle = try #require(batch)
            handle.finish(name)
        }
        #expect(preview.batches.map(\.result) == ["第二条","第一条"])
        #expect(Set(preview.batches.map(\.id)).count == 2)
        let latest = try #require(preview.latestID)
        let older = try #require(preview.batches.last?.id)
        #expect(preview.batch(id: latest)?.result == "第二条")
        #expect(preview.batch(id: older)?.result == "第一条")
        _ = preview.begin(session: session, kind: "rolling", redact: { $0 })
        #expect(preview.latestID != latest)
        #expect(preview.batch(id: latest)?.result == "第二条")
        preview.clear()
        #expect(preview.latestID == nil && preview.batch(id: latest) == nil)
        #expect(preview.enabled)
    }

    @Test func boundedAndClearedInBackground() throws {
        let preview = MemoryRequestPreview()
        let id = UUID()
        preview.setEnabled(false)
        #expect(!preview.enabled)
        let off = preview.begin(session: id, kind: "final", redact: { $0 })
        #expect(off == nil)
        preview.setEnabled(true)
        for n in 0...10 {
            let handleTicket = preview.begin(session: id, kind: "final", redact: { $0 })
            let handle = try #require(handleTicket)
            handle.finish("第\(n)次")
        }
        #expect(preview.batches.count == 10)
        #expect(preview.batches.first?.result == "第10次")
        #expect(preview.batches.last?.result == "第1次")
        preview.setEnabled(false)
        #expect(preview.batches.isEmpty)
    }

    @Test func clearedRequestCannotReappear() async throws {
        let preview = MemoryRequestPreview()
        preview.setEnabled(true)
        let id = UUID()
        let oldTicket = preview.begin(session: id, kind: "final", redact: { $0 })
        let old = try #require(oldTicket)
        let provider = old.provider(Stub { preview.clear() })
        let data = try await provider.completeJSON(system: "系统", user: "输入", timeout: .seconds(1))
        #expect(data == Data("原始回应".utf8))
        #expect(preview.enabled && preview.batches.isEmpty)
        let currentTicket = preview.begin(session: id, kind: "rolling", redact: { $0 })
        let current = try #require(currentTicket)
        _ = try await old.provider(Stub {}).completeJSON(system: "不应恢复", user: "不应恢复", timeout: .seconds(1))
        old.finish("过期")
        current.finish("新批")
        #expect(preview.batches.first?.steps.isEmpty == true)
        #expect(preview.batches.first?.result == "新批")
    }
}
#endif
