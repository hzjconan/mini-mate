#if DEBUG
import Foundation
import os

/// A Debug foreground preview, independent of telemetry, exports and the recording database.
public final class MemoryRequestPreview: Sendable {
    public struct Step: Identifiable, Sendable {
        public let id: UUID
        public let started = Date()
        public let title, system, user: String
        public let schema: String?
        public var content, requestBody, responseBody: String?
        public var statusCode: Int?
        public var elapsed: TimeInterval?
        public var status = "等待响应"
    }

    public struct Batch: Identifiable, Sendable {
        public let id = UUID()
        public let started = Date()
        public let session: UUID
        public let kind: String
        public var result = "整理中"
        public var invitationMessage: String?
        public var events: [String] = []
        public var steps: [Step] = []
        fileprivate var finished = false
    }

    private struct State {
        var enabled = true
        var batches = [Batch]()
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}
    public var batches: [Batch] { state.withLock { $0.batches } }
    public var latestID: UUID? { state.withLock { $0.batches.first?.id } }
    public func batch(id: UUID) -> Batch? { state.withLock { state in state.batches.first { $0.id == id } } }
    public var enabled: Bool { state.withLock { $0.enabled } }
    public func setEnabled(_ enabled: Bool) {
        state.withLock {
            $0.enabled = enabled
            if !enabled { $0.batches.removeAll() }
        }
    }
    public func clear() { state.withLock { $0.batches.removeAll() } }

    package typealias Redactor = @Sendable (String) -> String
    package func begin(session: UUID, kind: String, redact: @escaping Redactor) -> Handle? {
        state.withLock { state in
            guard state.enabled else { return nil }
            var batch = Batch(session: session, kind: kind)
            if kind == "invitation" { batch.result = "评估中" }
            state.batches.insert(batch, at: 0)
            if state.batches.count > 10 { state.batches.removeLast() }
            return Handle(owner: self, id: batch.id, redact: redact)
        }
    }

    /// Only begin() can insert a batch. A cleared, evicted or completed ticket stays invalid,
    /// even when a delayed provider returns after the same session has been resumed.
    package struct Handle: Sendable {
        fileprivate let owner: MemoryRequestPreview
        fileprivate let id: UUID
        fileprivate let redact: Redactor

        fileprivate func change(_ edit: @Sendable (inout Batch) -> Void) {
            owner.state.withLock { state in
                guard state.enabled, let i = state.batches.firstIndex(where: { $0.id == id }),
                      !state.batches[i].finished else { return }
                edit(&state.batches[i])
            }
        }

        package func provider(_ base: any TextLLMProvider) -> any TextLLMProvider {
            CapturingProvider(base: base, handle: self)
        }

        package func redacting(_ redact: @escaping Redactor) -> Self {
            Self(owner: owner, id: id, redact: redact)
        }

        package func progress(_ result: String, proposal: TreasureInvitation? = nil) {
            let message = proposal.map { redact($0.message) }
            change { batch in
                if let message, batch.invitationMessage == nil { batch.invitationMessage = message }
                if batch.events.last != result { batch.events.append(result) }
                batch.result = result
            }
        }

        package func finish(_ result: String) {
            change { batch in
                if batch.kind == "invitation" { batch.events.append(result) }
                batch.finished = true
                batch.result = result
                for i in batch.steps.indices where batch.steps[i].elapsed == nil {
                    batch.steps[i].status = batch.kind == "invitation" ? "已取消等待响应" : "等待已结束，未收到有效响应"
                    batch.steps[i].elapsed = Date().timeIntervalSince(batch.steps[i].started)
                }
            }
        }
    }

    // Scoped to one provider invocation. In particular, an overlapping final, K or song request
    // cannot overwrite a global "current request" or attach its response to the wrong step.
    @TaskLocal package static var invitation: Handle?
    @TaskLocal package static var current: Call?

    package struct Call: Sendable {
        fileprivate let batch: Handle
        fileprivate let id: UUID

        fileprivate func change(_ edit: @Sendable (inout Step) -> Void) {
            batch.change { row in
                guard let i = row.steps.firstIndex(where: { $0.id == id }) else { return }
                edit(&row.steps[i])
            }
        }

        // No URL, headers or credentials cross this boundary. Decode JSON strings before
        // redaction so escaped values and nested model text receive the same protection.
        private func display(_ data: Data) -> String? {
            let redact = batch.redact
            func clean(_ value: Any) -> Any {
                if let fields = value as? [String: Any] {
                    return fields.reduce(into: [String: Any]()) { result, pair in
                        let key = pair.key.lowercased()
                        let hidden = ["authorization","api_key","api-key","access_token","secret","token",
                                      "reasoning_content","reasoning","thinking"].contains(key)
                        result[redact(pair.key)] = hidden ? "[已隐藏]" : clean(pair.value)
                    }
                }
                if let list = value as? [Any] { return list.map(clean) }
                if let text = value as? String { return redact(text) }
                return value
            }
            if let object = try? JSONSerialization.jsonObject(with: data),
               let formatted = try? JSONSerialization.data(withJSONObject: clean(object),
                                                          options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
                return String(decoding: formatted, as: UTF8.self)
            }
            // Never fall back to unparsed transport bytes (for example a partial error body).
            return nil
        }

        package func request(_ data: Data) {
            let text = display(data)
            change { $0.requestBody = text }
        }
        package func response(_ data: Data?, status: Int) {
            let text = data.flatMap(display)
            change { $0.statusCode = status; $0.responseBody = text }
        }
    }

    private struct CapturingProvider: TextLLMProvider {
        let base: any TextLLMProvider
        let handle: Handle

        func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data {
            try await perform(system, user, nil) {
                try await base.completeJSON(system: system, user: user, timeout: timeout)
            }
        }
        func completeJSON(system: String, user: String, responseSchema: TextLLMJSONSchema?,
                          timeout: Duration) async throws -> Data {
            try await perform(system, user, responseSchema) {
                try await base.completeJSON(system: system, user: user, responseSchema: responseSchema, timeout: timeout)
            }
        }
        private func perform(_ system: String, _ user: String, _ schema: TextLLMJSONSchema?,
                             operation: () async throws -> Data) async throws -> Data {
            let prompt = handle.redact(system)
            let input = handle.redact(user)
            let format = schema.map { handle.redact(String(decoding: $0.schemaJSONData, as: UTF8.self)) }
            let ticket = Call(batch: handle, id: UUID())
            handle.change { batch in
                let title: String = switch schema?.name {
                case "treasure_invitation_pilot": "主动邀请"
                case "treasure_guess_confirmation": "猜谜确认"
                case "treasure_extract": "百宝箱提取"
                case "kq_subject_v1": "主体 K"
                case "treasure_joke_v1": "笑话主体与梗点"
                case "treasure_brain_gag_v1": "脑筋急转弯梗点"
                default: batch.steps.isEmpty ? "普通记忆" : "普通记忆重试"
                }
                let step = Step(id: ticket.id, title: title, system: prompt, user: input, schema: format)
                batch.steps.append(step)
            }
            do {
                let data = try await MemoryRequestPreview.$current.withValue(ticket) { try await operation() }
                let text = handle.redact(String(decoding: data, as: UTF8.self))
                ticket.change {
                    $0.content = text
                    $0.status = "已响应"
                    $0.elapsed = Date().timeIntervalSince($0.started)
                }
                return data
            } catch {
                let status: String = switch error {
                case is CancellationError: "已取消"
                case TextLLMError.timedOut: "请求超时"
                case TextLLMError.invalidResponse: "响应格式无效"
                default: "请求失败"
                }
                ticket.change { $0.status = status; $0.elapsed = Date().timeIntervalSince($0.started) }
                if schema?.name == "treasure_invitation_pilot" { handle.finish(status) }
                throw error
            }
        }
    }
}
#endif
