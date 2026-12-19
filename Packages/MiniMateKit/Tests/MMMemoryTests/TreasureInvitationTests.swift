import Foundation
import MMCore
import Testing
@testable import MMMemory

@MainActor struct TreasureInvitationTests {
    @Test func frequencyAndStorage() throws {
        let day = Date(timeIntervalSince1970: 1_770_000_000)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("library.store")
        do {
            let store = try MemoryStore(url: url)
            let version = try store.treasureLibraryVersion()
            #expect(try store.invitationFrequency().allows(day, draw: 23))
            try store.recordInvitation(at: day)
            let state = try store.invitationFrequency()
            #expect(!state.allows(day - 1, draw: 0))
            #expect(!state.allows(day + 599, draw: 0))
            #expect(state.allows(day + 600, draw: 0))
            #expect(!state.allows(day + 600, draw: 1))
            #expect(state.allows(day + 14400, draw: 23))
            for _ in 0..<3 { try store.recordInvitation(at: day) }
            #expect(try store.treasureLibraryVersion() == version)
        }
        let store = try MemoryStore(url: url)
        let state = try store.invitationFrequency()
        #expect(state.count == 4)
        #expect(!state.allows(day, draw: 0))
        #expect(state.allows(day + 86400, draw: 23))
        try store.recordInvitation(at: day + 86400)
        #expect(try store.invitationFrequency().count == 1)
        try store.setTreasureInvitationsAllowed(false)
        #expect(throws: (any Error).self) { try store.recordInvitation(at: day) }
    }

    @Test func strictResponseAndInput() throws {
        let turns = (1...4).map { TreasureInvitation.Turn(user: "用户\($0)", emotion: "happy", assistant: "好", tags: ["gentle"]) }
        let request = TreasureInvitation.request(turns, activities: [.listen])
        #expect(!request.contains("用户1"))
        #expect(request.hasPrefix("可邀请的活动：listen\n最近对话：\n用户（happy）：用户2\n小瓜（gentle）：好"))
        func parse(_ message: String) -> String? {
            TreasureInvitation.parse(Data(message.utf8), activities: [.listen])?.message
        }
        #expect(parse(#"{"type":"listen","message":"想听听，可以吗？"}"#) == "想听听，可以吗？")
        for bad in [#"{"type":"listen","type":"listen","message":"好？"}"#,
                    #"{"type":"listen","message":"好？",}"#, #"{"type":"none","message":""}"#, #"{"type":"challenge","message":"好？"}"#,
                    #"{"type":"listen","message":"好？","extra":1}"#, #"{"type":"listen","message":"<cmd:test>"}"#,
                    #"{"type":"listen","message":"好\n吗"}"#, #"{"type":"listen","message":" "}"#,
                    #"{"type":"listen","message":"123456789012345678901234567890123"}"#, "{}"] {
            #expect(parse(bad) == nil)
        }
    }
}

private actor InvitationFixture: TreasureFinalProvider {
    var inputs: [String] = []
    func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data {
        Issue.record("邀请缺少严格响应结构")
        throw CancellationError()
    }
    func completeJSON(system: String, user: String, responseSchema: TextLLMJSONSchema?,
                      timeout: Duration) async throws -> Data {
        inputs.append(user)
        #expect(responseSchema?.name == "treasure_invitation_pilot")
        #expect(responseSchema?.strict == true)
        #expect(system.hasPrefix("最高优先级"))
        #expect(timeout == .seconds(4))
        if inputs.count > 1 { throw CancellationError() }
        return Data(#"{"type":"listen","message":"能听听吗？"}"#.utf8)
    }
}

extension TreasureInvitationTests {
    @Test func requestScopeAndNoRetry() async throws {
        let provider = InvitationFixture()
        let service = MemoryMaintenance(store: try MemoryStore(inMemory: true), provider: provider,
                                        enableLookup: true, characterLimit: { 500 })
        let turn = TreasureInvitation.Turn(user: "我的趣事", emotion: "calm", assistant: "嗯。", tags: ["gentle"])
        let tooLong = TreasureInvitation.Turn(user: String(repeating: "云", count: 500),
                                               emotion: "happy", assistant: "嗯。", tags: [])
        #expect(await service.invitation([turn], activities: [.listen], authorized: { false }) == nil)
        #expect(await service.invitation([tooLong], activities: [.listen], authorized: { true }) == nil)
        #expect(await provider.inputs.isEmpty)
        let result = await service.invitation([turn], activities: [.listen], authorized: { true })
        #expect(result?.message == "能听听吗？")
        #expect(await provider.inputs == ["可邀请的活动：listen\n最近对话：\n用户（calm）：我的趣事\n小瓜（gentle）：嗯。"])
        #expect(await service.invitation([turn], activities: [.listen], authorized: { true }) == nil)
        #expect(await provider.inputs.count == 2)
    }
}

#if DEBUG
private actor InvitationPreviewFixture: TreasureFinalProvider {
    var count = 0
    func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data {
        throw TextLLMError.invalidResponse
    }
    func completeJSON(system: String, user: String, responseSchema: TextLLMJSONSchema?,
                      timeout: Duration) async throws -> Data {
        count += 1
        await Task.yield()
        MemoryRequestPreview.current?.request(Data(#"{"input":"PRIVATE"}"#.utf8))
        MemoryRequestPreview.current?.response(Data(#"{"reasoning_content":"hidden","content":"PRIVATE"}"#.utf8), status: 200)
        if user.contains("超时") { throw TextLLMError.timedOut }
        if user.contains("取消") { throw CancellationError() }
        if user.contains("失败") { throw TextLLMError.unavailable }
        if user.contains("无效") { return Data(#"{"type":"none","message":"有内容"}"#.utf8) }
        if user.contains("放弃") { return Data(#"{"type":"none","message":""}"#.utf8) }
        return Data(#"{"type":"listen","message":"PRIVATE？"}"#.utf8)
    }
}

extension TreasureInvitationTests {
    @Test func invitationPreviewIsolation() async throws {
        let preview = MemoryRequestPreview()
        let provider = InvitationPreviewFixture()
        let service = MemoryMaintenance(store: try MemoryStore(inMemory: true), provider: provider, enableLookup: true)
        let maintenancePreview = MemoryRequestPreview()
        service.attachPreview(maintenancePreview) { $0.replacingOccurrences(of: "PRIVATE", with: "***") }
        let cases = ["邀请":"已生成 · listen", "放弃":"模型选择 none", "无效":"响应格式无效",
                     "超时":"请求超时", "取消":"已取消", "失败":"请求失败", "未授权":"未发送"]
        await withTaskGroup(of: Void.self) { group in
            for key in cases.keys {
                group.addTask {
                    let handle = preview.begin(session: UUID(), kind: "invitation") { _ in "[已隐藏]" }
                    let turn = TreasureInvitation.Turn(user: key + "PRIVATE", emotion: "happy", assistant: "嗯", tags: [])
                    _ = await MemoryRequestPreview.$invitation.withValue(handle) {
                        await service.invitation([turn], activities: [.listen], authorized: { key != "未授权" })
                    }
                }
            }
        }
        #expect(await provider.count == 6)
        #expect(maintenancePreview.batches.isEmpty)
        #expect(preview.batches.count == 7)
        for (key, result) in cases {
            let batch = try #require(preview.batches.first { $0.steps.first?.user.contains("用户（happy）：" + key + "***") ?? (key == "未授权") })
            #expect(batch.result.contains(result))
            if key == "未授权" { #expect(batch.steps.isEmpty); continue }
            let step = try #require(batch.steps.first)
            #expect(step.title == "主动邀请")
            #expect(step.statusCode == 200)
            #expect(step.elapsed != nil)
            #expect(step.requestBody?.contains("***") == true)
            #expect(step.responseBody?.contains("hidden") == false)
            #expect(!String(describing: batch).contains("PRIVATE"))
            if key == "邀请" { #expect(batch.invitationMessage == "***？") }
        }
        let ticket = preview.begin(session: UUID(), kind: "invitation") { $0 }
        preview.clear()
        ticket?.finish("迟到")
        #expect(preview.batches.isEmpty)
    }
}
#endif
