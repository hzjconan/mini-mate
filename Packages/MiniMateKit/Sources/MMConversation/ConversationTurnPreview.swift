#if DEBUG
import Foundation
import MMCore
import os

/// Debug 面板专用。预览只属于一个引擎，绝不并入诊断流、指标或会话历史。
public final class ConversationTurnPreview: Sendable {
    public struct Turn: Sendable {
        public internal(set) var transcript = ""
        public internal(set) var isFinal = false
        public internal(set) var modelOutput = ""
        public internal(set) var commands: [AssistantCommand] = []
    }

    public struct Presentation {
        public let title: String
        public let local: Turn?
    }

    public static func presentation(for id: UUID, preview: ConversationTurnPreview?, active: Bool) -> Presentation {
        guard active, let local = preview?.turn(id) else {
            return Presentation(title: "本轮原文不可查看", local: nil)
        }
        let title: String
        if local.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            title = local.isFinal ? "转写终稿为空" : "尚未收到转写"
        } else {
            title = local.isFinal ? "已转写 · 展开查看" : "转写中"
        }
        return Presentation(title: title, local: local)
    }

    private struct Entry {
        let id: UUID
        var turn = Turn()
    }

    private let entries = OSAllocatedUnfairLock(initialState: [Entry]())

    public init() {}

    public func turn(_ id: UUID) -> Turn? {
        entries.withLock { $0.last { $0.id == id }?.turn }
    }

    var isEmpty: Bool { entries.withLock { $0.isEmpty } }

    func begin(_ id: UUID, limit: Int) {
        entries.withLock {
            guard limit > 0, !$0.contains(where: { $0.id == id }) else { return }
            $0.append(Entry(id: id))
            if $0.count > limit { $0.removeFirst($0.count - limit) }
        }
    }

    private func update(_ id: UUID, _ change: @Sendable (inout Turn) -> Void) {
        entries.withLock { items in
            guard let index = items.lastIndex(where: { $0.id == id }) else { return }
            change(&items[index].turn)
        }
    }

    func transcribe(_ id: UUID, text: String, final: Bool) {
        update(id) {
            guard final || !$0.isFinal else { return }
            $0.transcript = text
            $0.isFinal = final
        }
    }

    func append(_ delta: String, to id: UUID) {
        update(id) { $0.modelOutput += delta }
    }

    func parsed(_ command: AssistantCommand, in id: UUID) {
        update(id) {
            if !$0.commands.contains(command) { $0.commands.append(command) }
        }
    }

    public func clear() { entries.withLock { $0.removeAll() } }
}
#endif
