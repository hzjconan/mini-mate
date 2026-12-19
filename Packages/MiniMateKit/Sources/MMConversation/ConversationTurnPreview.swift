#if DEBUG
import Foundation
import MMCore
import os

/// Debug 面板专用。预览只属于一个引擎，绝不并入诊断流、指标或会话历史。
public final class ConversationTurnPreview: Sendable {
    public struct Gag: Sendable, Hashable {
        public let number: String
        public let cue: String
        public let id: UUID
    }

    public struct Context: Sendable, Hashable {
        public let system: String
        public let extra: String
        public let rules: String
        public let gags: [Gag]
        public let dynamic: String
    }

    /// Reports only model markup and its binding to this turn, never a semantic verdict.
    public enum GagMarker: Sendable, Equatable {
        case none
        case matched(Int)
        case unresolved(Int)
        case rejected(TagParser.GagRejection)
    }

    public struct Turn: Sendable {
        public internal(set) var context: Context?
        public internal(set) var unconfirmed = false
        public internal(set) var transcript = ""
        public internal(set) var isFinal = false
        public internal(set) var modelOutput = ""
        public internal(set) var gagMarker: GagMarker = .none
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

    private struct State {
        var entries: [Entry] = []
        var active = true
        var serial: UInt64 = 0
        var confirmed: UInt64 = 0
        var context: Context?
        var confirmedFingerprint: Int?
        var cooldownEnabled = true

        mutating func clear() {
            entries.removeAll()
            context = nil
            confirmedFingerprint = nil
            serial &+= 1
            confirmed = serial
        }
    }

    struct Update: Sendable {
        let preview: ConversationTurnPreview
        let serial: UInt64
        let context: Context

        func confirm() {
            preview.state.withLock {
                guard serial > $0.confirmed else { return }
                $0.context = $0.active ? context : nil
                $0.confirmedFingerprint = context.hashValue
                $0.confirmed = serial
            }
        }
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var gagCooldownEnabled: Bool {
        get { state.withLock { $0.cooldownEnabled } }
        set { state.withLock { $0.cooldownEnabled = newValue } }
    }

    public func setActive(_ active: Bool) {
        state.withLock {
            $0.active = active
            if !active {
                let fingerprint = $0.confirmed == $0.serial ? $0.confirmedFingerprint : nil
                $0.clear()
                $0.confirmedFingerprint = fingerprint
            }
        }
    }

    var needsRestore: Bool {
        state.withLock { $0.active && $0.context == nil && $0.confirmedFingerprint != nil }
    }

    // Backgrounding drops all preview text. Reuse live engine state only if it still
    // matches the confirmed fields, including the local ID mapping. No network update.
    func restore(_ context: Context) {
        state.withLock {
            guard $0.active, $0.context == nil, $0.confirmedFingerprint == context.hashValue else { return }
            $0.context = context
        }
    }

    func stage(_ context: Context) -> Update? {
        state.withLock {
            $0.serial &+= 1
            return Update(preview: self, serial: $0.serial, context: context)
        }
    }

    public func turn(_ id: UUID) -> Turn? {
        state.withLock { $0.entries.last { $0.id == id }?.turn }
    }

    var isEmpty: Bool { state.withLock { $0.entries.isEmpty } }

    func begin(_ id: UUID, limit: Int) {
        state.withLock {
            guard $0.active, limit > 0, !$0.entries.contains(where: { $0.id == id }) else { return }
            let turn = Turn(context: $0.context, unconfirmed: $0.serial != $0.confirmed)
            $0.entries.append(Entry(id: id, turn: turn))
            if $0.entries.count > limit { $0.entries.removeFirst($0.entries.count - limit) }
        }
    }

    private func update(_ id: UUID, _ change: @Sendable (inout Turn) -> Void) {
        state.withLock { state in
            guard let index = state.entries.lastIndex(where: { $0.id == id }) else { return }
            change(&state.entries[index].turn)
        }
    }

    func transcribe(_ id: UUID, text: String, final: Bool) {
        update(id) {
            guard final || !$0.isFinal else { return }
            $0.transcript = text
            $0.isFinal = final
        }
    }

    func append(_ delta: String, to id: UUID, gagNumber: Int?, key: TreasureCandidateKey?,
                rejection: TagParser.GagRejection? = nil) {
        update(id) { turn in
            turn.modelOutput += delta
            // The streaming parser can invalidate a previously accepted number on a duplicate.
            guard let number = gagNumber else {
                turn.gagMarker = rejection.map(GagMarker.rejected) ?? .none
                return
            }
            guard let key, let list = turn.context?.gags, number > 0, number <= list.count,
                  list[number - 1].id == key.id else {
                turn.gagMarker = .unresolved(number)
                return
            }
            turn.gagMarker = .matched(number)
        }
    }

    func parsed(_ command: AssistantCommand, in id: UUID) {
        update(id) {
            if !$0.commands.contains(command) { $0.commands.append(command) }
        }
    }

    public func clear() { state.withLock { $0.clear() } }
}
#endif
